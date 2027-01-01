import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:wnacg/backend/html_parsing_helpers.dart';

import 'comments_models.dart';

/// Official site pagination batch size evidenced in `/statics/comment/comment.js`
/// (`done = ($('#plList .plItem').length < 10)`).
const int officialCommentPageSize = 10;

const List<String> _commentExtraChallengeMarkers = <String>[
  'g-recaptcha',
  'hcaptcha',
  '请完成验证',
  '請完成驗證',
  '人机验证',
  '人機驗證',
  '安全验证',
  '安全驗證',
];

const List<String> _permissionMarkers = <String>[
  '您沒有權限',
  '您没有权限',
  '需要登錄',
  '需要登录',
  '請先登入',
  '请先登录',
  '請登入後查看',
  '请登录后查看',
  '僅限會員',
  '仅限会员',
  '無權訪問',
  '无权访问',
  '評論區已關閉',
  '评论区已关闭',
  '暫不開放評論',
  '暂不开放评论',
];

const Set<String> _blockedNodeTags = <String>{
  'script',
  'style',
  'noscript',
  'iframe',
  'object',
  'embed',
  'img',
  'svg',
  'canvas',
  'video',
  'audio',
  'picture',
  'source',
  'form',
  'input',
  'textarea',
  'select',
  'button',
};

const Set<String> _commentExtraAdClassTokens = <String>{'gg', 'dlh'};

final RegExp _controlCharExceptNewline = RegExp(r'[\x00-\x09\x0B-\x1F\x7F]');
final RegExp _inlineWhitespacePattern = RegExp(r'[ \t\r\f\v]+');
final RegExp _allWhitespacePattern = RegExp(r'\s+');
final RegExp _totalCountPattern = RegExp(r'[（(]\s*(\d+)\s*[）)]');
final RegExp _digitsOnlyPattern = RegExp(r'^\d+$');

/// Parses either a full `/comment-index-aid-<ID>.html` HTML document
/// (`isFragment: false`) or a `/?ctl=comment&act=frag&aid=<ID>&sort=...&page=...`
/// HTML fragment (`isFragment: true`) into plain-text, deduplicated comment data.
///
/// Refuses to render or retain scripts, images, ads, or clickable links.
ComicCommentsPage parseCommentPageHtml(
  String rawHtml, {
  required int page,
  required CommentSort sort,
  required bool isFragment,
}) {
  if (page < 1) {
    throw const CommentLoadException(CommentErrorKind.invalidRequest, '评论页码无效');
  }

  final trimmed = rawHtml.trim();
  if (trimmed.isEmpty) {
    if (isFragment && page > 1) {
      return ComicCommentsPage(
        items: const <ComicCommentItem>[],
        page: page,
        sort: sort,
        hasMore: false,
      );
    }
    throw const CommentLoadException(
      CommentErrorKind.parseError,
      '评论页返回为空，请稍后重试',
    );
  }

  if (_containsChallengeMarker(trimmed)) {
    throw const CommentLoadException(
      CommentErrorKind.challenge,
      '站点触发人机验证或访问挑战，暂无法加载评论，请稍后重试',
    );
  }

  final dom.Document document = html_parser.parse(rawHtml);

  // Locate recognized comment containers before checking generic permission
  // markers, because normal anonymous comment pages contain `.cmGuest`
  // ("請 登入 後發表評論") even when comments are readable.
  final dom.Element? plWrap = document.querySelector('#plWrap');
  final dom.Element? plList =
      plWrap?.querySelector('#plList') ?? document.querySelector('#plList');
  final dom.Element searchRoot =
      plList ?? plWrap ?? document.body ?? document.documentElement!;

  final List<dom.Element> rawItems = searchRoot
      .querySelectorAll('.plItem')
      .where(
        (el) => !isInsideBlockedAdNode(
          el,
          extraClassTokens: _commentExtraAdClassTokens,
          checkAdIdPrefix: false,
          matchDataAdxadPrefix: true,
        ),
      )
      .toList();
  final bool hasEmptyMarker = searchRoot.querySelector('.plEmpty') != null;
  final bool hasCommentContainer = plWrap != null || plList != null;

  if (rawItems.isEmpty && !hasEmptyMarker) {
    if (_looksPermissionRestricted(document, trimmed)) {
      throw const CommentLoadException(
        CommentErrorKind.permissionRestricted,
        '当前评论区需要登录或存在权限限制，暂无法查看',
      );
    }
    if (isFragment) {
      // Unrecognized full HTML page returned to a fragment request (e.g.
      // unexpected fallback page) should not be treated silently as empty.
      if (document.querySelector('html') != null &&
          (rawHtml.toLowerCase().contains('<html') ||
              rawHtml.toLowerCase().contains('<body'))) {
        throw const CommentLoadException(
          CommentErrorKind.parseError,
          '评论分页结构未识别，站点页面可能已调整',
        );
      }
      if (page > 1) {
        return ComicCommentsPage(
          items: const <ComicCommentItem>[],
          page: page,
          sort: sort,
          hasMore: false,
        );
      }
      throw const CommentLoadException(
        CommentErrorKind.parseError,
        '评论片段结构未识别，站点页面可能已调整',
      );
    }
    if (!hasCommentContainer) {
      throw const CommentLoadException(
        CommentErrorKind.parseError,
        '未识别到官网评论区结构，站点页面可能已调整',
      );
    }
  }

  final int? totalCount = isFragment
      ? null
      : _parseTotalCount(plWrap ?? document);
  final List<CommentSort> availableSorts = isFragment
      ? const <CommentSort>[CommentSort.hot, CommentSort.newest]
      : _parseAvailableSorts(plWrap ?? document);

  final items = <ComicCommentItem>[];
  final seenKeys = <String>{};
  for (final element in rawItems) {
    final parsed = _parseTopLevelComment(element);
    if (parsed == null) {
      continue;
    }
    if (seenKeys.add(parsed.dedupKey)) {
      items.add(parsed);
    }
  }

  final bool hasMore =
      !hasEmptyMarker && rawItems.length >= officialCommentPageSize;

  return ComicCommentsPage(
    items: List<ComicCommentItem>.unmodifiable(items),
    page: page,
    sort: sort,
    totalCount: totalCount,
    hasMore: hasMore,
    availableSorts: availableSorts,
  );
}

bool _containsChallengeMarker(String raw) {
  return findChallengeMarker(
        raw,
        extraMarkers: _commentExtraChallengeMarkers,
      ) !=
      null;
}

bool _looksPermissionRestricted(dom.Document document, String rawHtml) {
  // Inspect body text excluding header/nav/guest-post bar if present.
  final body = document.body;
  final textToInspect = body != null
      ? _extractSanitizedBodyForChecks(body)
      : rawHtml;
  for (final marker in _permissionMarkers) {
    if (textToInspect.contains(marker)) {
      return true;
    }
  }
  final loginForm = document.querySelector(
    'form[action*="users-check_login"], form[action*="users-login"]',
  );
  if (loginForm != null) {
    return true;
  }
  return false;
}

String _extractSanitizedBodyForChecks(dom.Element body) {
  final buffer = StringBuffer();
  void visit(dom.Node node) {
    if (node is dom.Text) {
      buffer.write(node.text);
      return;
    }
    if (node is dom.Element) {
      final tag = node.localName?.toLowerCase();
      if (tag == 'script' || tag == 'style' || tag == 'noscript') {
        return;
      }
      final id = node.id.toLowerCase();
      if (id == 'header' || id == 'settings_person' || id == 'tabs') {
        return;
      }
      if (node.classes.contains('cmGuest')) {
        return;
      }
      for (final child in node.nodes) {
        visit(child);
      }
    }
  }

  for (final child in body.nodes) {
    visit(child);
  }
  return buffer.toString();
}

int? _parseTotalCount(dom.Node scope) {
  dom.Element? titleEl;
  if (scope is dom.Element) {
    titleEl = scope.querySelector('.cmListTit');
  } else if (scope is dom.Document) {
    titleEl = scope.querySelector('.cmListTit');
  }
  if (titleEl == null) {
    return null;
  }
  final text = _cleanSingleLine(extractPlainText(titleEl));
  final match = _totalCountPattern.firstMatch(text);
  if (match == null) {
    return null;
  }
  return int.tryParse(match.group(1)!);
}

List<CommentSort> _parseAvailableSorts(dom.Node scope) {
  final List<dom.Element> buttons;
  if (scope is dom.Element) {
    buttons = scope.querySelectorAll('.plSortBtn[data-sort]');
  } else if (scope is dom.Document) {
    buttons = scope.querySelectorAll('.plSortBtn[data-sort]');
  } else {
    buttons = const <dom.Element>[];
  }
  final result = <CommentSort>[];
  for (final btn in buttons) {
    final parsed = CommentSort.tryParse(btn.attributes['data-sort']);
    if (parsed != null && !result.contains(parsed)) {
      result.add(parsed);
    }
  }
  if (result.isEmpty) {
    return const <CommentSort>[CommentSort.hot, CommentSort.newest];
  }
  return List<CommentSort>.unmodifiable(result);
}

ComicCommentItem? _parseTopLevelComment(dom.Element itemEl) {
  final String id = _extractNumericId(itemEl);
  final dom.Element? bodyEl = _firstDirectOrScopedElement(
    itemEl,
    selector: '.plBody',
    excludeAncestors: const <String>{'plReplies'},
  );
  final dom.Element contentScope = bodyEl ?? itemEl;

  final dom.Element? headEl = _firstScopedElement(
    contentScope,
    selector: '.plHead',
    excludeAncestors: const <String>{'plReplies'},
  );
  final String author = _cleanSingleLine(
    _extractTextIfPresent(
      _firstScopedElement(
        headEl ?? contentScope,
        selector: '.plName',
        excludeAncestors: const <String>{'plReplies'},
      ),
    ),
  );
  final String timeText = _cleanSingleLine(
    _extractTextIfPresent(
      _firstScopedElement(
        headEl ?? contentScope,
        selector: '.plTime',
        excludeAncestors: const <String>{'plReplies'},
      ),
    ),
  );

  // Check folded comment markup evidenced in comment.js (`.plFold` / `.plHidden`).
  final dom.Element? foldEl = _firstScopedElement(
    contentScope,
    selector: '.plFold',
    excludeAncestors: const <String>{'plReplies'},
  );
  final dom.Element? hiddenEl = _firstScopedElement(
    contentScope,
    selector: '.plHidden',
    excludeAncestors: const <String>{'plReplies'},
  );

  final dom.Element? textEl = _firstScopedElement(
    contentScope,
    selector: '.plText',
    excludeAncestors: const <String>{'plReplies'},
  );

  String content = extractPlainText(textEl);
  if (content.isEmpty && hiddenEl != null) {
    final hiddenTextEl = hiddenEl.querySelector('.plText') ?? hiddenEl;
    content = extractPlainText(hiddenTextEl);
  }

  final bool isFolded = foldEl != null || hiddenEl != null;
  String? foldReason;
  if (isFolded && foldEl != null) {
    final rawFold = _extractFoldReason(foldEl);
    if (rawFold.isNotEmpty) {
      foldReason = rawFold;
    }
  }

  final List<ComicCommentReply> replies = _parseReplies(itemEl);

  if (author.isEmpty && content.isEmpty && replies.isEmpty) {
    return null;
  }

  return ComicCommentItem(
    id: id,
    author: author.isEmpty ? '匿名用户' : author,
    timeText: timeText,
    content: content,
    replies: replies,
    isFolded: isFolded,
    foldReason: foldReason,
  );
}

List<ComicCommentReply> _parseReplies(dom.Element itemEl) {
  final dom.Element? repliesWrap = itemEl.querySelector('.plReplies');
  if (repliesWrap == null ||
      isInsideBlockedAdNode(
        repliesWrap,
        extraClassTokens: _commentExtraAdClassTokens,
        checkAdIdPrefix: false,
        matchDataAdxadPrefix: true,
      )) {
    return const <ComicCommentReply>[];
  }

  // Official site renders `.plReHot` (preview) AND `.plReFull` (complete list)
  // when there are more replies, or only `.plReHot` when all replies fit.
  // Prefer `.plReFull` when present to avoid duplicating preview replies.
  final dom.Element? fullBox = repliesWrap.querySelector('.plReFull');
  final dom.Element? hotBox = repliesWrap.querySelector('.plReHot');

  List<dom.Element> replyNodes = const <dom.Element>[];
  if (fullBox != null) {
    replyNodes = fullBox.querySelectorAll('.plRe');
  }
  if (replyNodes.isEmpty && hotBox != null) {
    replyNodes = hotBox.querySelectorAll('.plRe');
  }
  if (replyNodes.isEmpty) {
    replyNodes = repliesWrap.querySelectorAll('.plRe');
  }

  final replies = <ComicCommentReply>[];
  final seen = <String>{};
  for (final reEl in replyNodes) {
    if (isInsideBlockedAdNode(
      reEl,
      extraClassTokens: _commentExtraAdClassTokens,
      checkAdIdPrefix: false,
      matchDataAdxadPrefix: true,
    )) {
      continue;
    }
    final dom.Element reScope = reEl.querySelector('.plReBody') ?? reEl;
    final dom.Element? headEl = reScope.querySelector('.plHead');
    final String id = _extractNumericId(reEl);
    final String author = _cleanSingleLine(
      _extractTextIfPresent((headEl ?? reScope).querySelector('.plName')),
    );
    final String rawReplyTo = _cleanSingleLine(
      _extractTextIfPresent((headEl ?? reScope).querySelector('.plReTo')),
    );
    final String timeText = _cleanSingleLine(
      _extractTextIfPresent((headEl ?? reScope).querySelector('.plTime')),
    );
    final String content = extractPlainText(reScope.querySelector('.plText'));

    if (author.isEmpty && content.isEmpty) {
      continue;
    }

    final reply = ComicCommentReply(
      id: id,
      author: author.isEmpty ? '匿名用户' : author,
      replyTo: rawReplyTo.isEmpty ? null : rawReplyTo,
      timeText: timeText,
      content: content,
    );
    if (seen.add(reply.dedupKey)) {
      replies.add(reply);
    }
  }

  return List<ComicCommentReply>.unmodifiable(replies);
}

String _extractFoldReason(dom.Element foldEl) {
  final buffer = StringBuffer();
  void visit(dom.Node node) {
    if (node is dom.Text) {
      buffer.write(node.text);
      return;
    }
    if (node is dom.Element) {
      final tag = node.localName?.toLowerCase();
      if (tag != null && _blockedNodeTags.contains(tag)) {
        return;
      }
      if (node.classes.contains('plFoldShow') ||
          isBlockedAdNode(
            node,
            extraClassTokens: _commentExtraAdClassTokens,
            checkAdIdPrefix: false,
            matchDataAdxadPrefix: true,
          )) {
        return;
      }
      for (final child in node.nodes) {
        visit(child);
      }
    }
  }

  for (final child in foldEl.nodes) {
    visit(child);
  }
  return _cleanSingleLine(buffer.toString());
}

String _extractNumericId(dom.Element el) {
  final dataId = el.attributes['data-id']?.trim();
  if (dataId != null && _digitsOnlyPattern.hasMatch(dataId)) {
    return dataId;
  }
  final domId = el.id.trim();
  if (_digitsOnlyPattern.hasMatch(domId)) {
    return domId;
  }
  return '';
}

dom.Element? _firstDirectOrScopedElement(
  dom.Element root, {
  required String selector,
  required Set<String> excludeAncestors,
}) {
  return _firstScopedElement(
    root,
    selector: selector,
    excludeAncestors: excludeAncestors,
  );
}

dom.Element? _firstScopedElement(
  dom.Element root, {
  required String selector,
  required Set<String> excludeAncestors,
}) {
  for (final candidate in root.querySelectorAll(selector)) {
    if (isInsideBlockedAdNode(
      candidate,
      extraClassTokens: _commentExtraAdClassTokens,
      checkAdIdPrefix: false,
      matchDataAdxadPrefix: true,
    )) {
      continue;
    }
    if (_hasExcludedAncestorBetween(candidate, root, excludeAncestors)) {
      continue;
    }
    return candidate;
  }
  return null;
}

bool _hasExcludedAncestorBetween(
  dom.Element node,
  dom.Element stopAt,
  Set<String> excludedClasses,
) {
  dom.Element? current = node.parent;
  while (current != null && !identical(current, stopAt)) {
    for (final cls in current.classes) {
      if (excludedClasses.contains(cls)) {
        return true;
      }
    }
    current = current.parent;
  }
  return false;
}

String _extractTextIfPresent(dom.Element? el) {
  if (el == null) {
    return '';
  }
  return extractPlainText(el);
}

/// Extracts sanitized plain text from a DOM subtree, preserving `<br>` line
/// breaks while dropping scripts, styles, images, media, forms, ad nodes, and
/// interactive/clickable link attributes.
String extractPlainText(dom.Element? root) {
  if (root == null) {
    return '';
  }
  final buffer = StringBuffer();

  void visit(dom.Node node) {
    if (node is dom.Text) {
      buffer.write(node.text);
      return;
    }
    if (node is dom.Element) {
      final tag = node.localName?.toLowerCase();
      if (tag == 'img' &&
          node.classes.contains('cmt-st') &&
          root.classes.contains('plText') &&
          !isBlockedAdNode(node)) {
        // Preserve only the short text label of an official inline sticker.
        final label = node.attributes['alt']?.trim() ?? '';
        if (RegExp(r'^\[[^\[\]\r\n]{1,40}\]$').hasMatch(label)) {
          buffer.write(label);
        }
        return;
      }
      if (tag != null && _blockedNodeTags.contains(tag)) {
        return;
      }
      if (isBlockedAdNode(
            node,
            extraClassTokens: _commentExtraAdClassTokens,
            checkAdIdPrefix: false,
            matchDataAdxadPrefix: true,
          ) ||
          node.classes.contains('plMeta') ||
          node.classes.contains('plAv') ||
          node.classes.contains('plReAv')) {
        return;
      }
      if (tag == 'br') {
        buffer.write('\n');
        return;
      }
      final isBlock = tag == 'p' || tag == 'div' || tag == 'li';
      if (isBlock && buffer.isNotEmpty) {
        buffer.write('\n');
      }
      for (final child in node.nodes) {
        visit(child);
      }
      if (isBlock) {
        buffer.write('\n');
      }
    }
  }

  for (final child in root.nodes) {
    visit(child);
  }

  final raw = buffer.toString().replaceAll(_controlCharExceptNewline, '');
  final lines = raw.split('\n');
  final normalized = <String>[];
  for (final line in lines) {
    final cleaned = line.replaceAll(_inlineWhitespacePattern, ' ').trim();
    if (cleaned.isEmpty) {
      // Allow at most one consecutive blank line inside multi-paragraph text.
      if (normalized.isNotEmpty && normalized.last.isNotEmpty) {
        normalized.add('');
      }
    } else {
      normalized.add(cleaned);
    }
  }
  while (normalized.isNotEmpty && normalized.last.isEmpty) {
    normalized.removeLast();
  }
  return normalized.join('\n');
}

String _cleanSingleLine(String raw) {
  return raw
      .replaceAll(_controlCharExceptNewline, '')
      .replaceAll(_allWhitespacePattern, ' ')
      .trim();
}
